import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../strings.dart';
import '../design/app_constants.dart';
import '../model/priority.dart';
import '../model/typical_problem.dart';
import '../widgets/app_bottom_sheet.dart';
import 'result_controls.dart';

/// Результат замены недоступной неисправности при конфликте
/// `422 invalid_problem_report` (бэкенд `04a8858`).
class ProblemReplacementResult {
  final String faultUuid;
  final String? faultTitle;
  final bool isOtherFault;
  final String? priority;
  final String? comment;

  ProblemReplacementResult.typical(
    TypicalProblem problem, {
    required this.comment,
  })  : faultUuid = problem.uuid,
        faultTitle = problem.title,
        isOtherFault = false,
        priority = '';

  const ProblemReplacementResult.other({
    required String this.priority,
    required String this.comment,
  })  : faultUuid = '',
        faultTitle = null,
        isOtherFault = true;
}

/// Открывает 2-режимный нижний лист замены недоступной неисправности:
/// 1. выбор другой активной типовой неисправности этого оборудования;
/// 2. переоформление проблемы как «Другое» с выбором приоритета и обязательным
///    комментарием `1..500` символов.
Future<ProblemReplacementResult?> showProblemReplacementSheet(
  BuildContext context, {
  required List<TypicalProblem> Function() loadProblems,
  required String initialComment,
  String? initialPriority,
  Future<void> Function()? onRefresh,
}) {
  return showModalBottomSheet<ProblemReplacementResult>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: appBottomSheetConstraints(context),
    builder: (ctx) => _ProblemReplacementSheet(
      loadProblems: loadProblems,
      initialComment: initialComment,
      initialPriority: initialPriority,
      onRefresh: onRefresh,
    ),
  );
}

class _ProblemReplacementSheet extends StatefulWidget {
  final List<TypicalProblem> Function() loadProblems;
  final String initialComment;
  final String? initialPriority;
  final Future<void> Function()? onRefresh;

  const _ProblemReplacementSheet({
    required this.loadProblems,
    required this.initialComment,
    this.initialPriority,
    this.onRefresh,
  });

  @override
  State<_ProblemReplacementSheet> createState() =>
      _ProblemReplacementSheetState();
}

class _ProblemReplacementSheetState extends State<_ProblemReplacementSheet> {
  static final List<Priority> _priorities = [
    Priorities.LOW,
    Priorities.MEDIUM,
    Priorities.HIGH,
  ];

  bool _otherMode = false;
  bool _refreshing = false;
  late List<TypicalProblem> _problems = widget.loadProblems();
  late final TextEditingController _commentController;
  String? _selectedPriority;
  String? _priorityError;
  String? _commentError;

  @override
  void initState() {
    super.initState();
    final initialText = widget.initialComment.length <= problemDescriptionLimit
        ? widget.initialComment
        : const Utf16LengthLimitingFormatter(problemDescriptionLimit)
            .formatEditUpdate(
              TextEditingValue.empty,
              TextEditingValue(text: widget.initialComment),
            )
            .text;
    _commentController = TextEditingController(text: initialText);
    final rawPriority = (widget.initialPriority ?? '').trim().toLowerCase();
    if (_priorities.any((p) => p.value == rawPriority)) {
      _selectedPriority = rawPriority;
    }
    if (widget.onRefresh != null) {
      unawaited(_refresh());
    }
  }

  Future<void> _refresh() async {
    if (_refreshing || widget.onRefresh == null) return;
    setState(() => _refreshing = true);
    try {
      await widget.onRefresh!();
    } catch (_) {
      // Остаёмся на локальном кэше.
    } finally {
      if (mounted) {
        setState(() {
          _refreshing = false;
          _problems = widget.loadProblems();
        });
      }
    }
  }

  @override
  void dispose() {
    _commentController.dispose();
    super.dispose();
  }

  void _submitOther() {
    final trimmed = _commentController.text.trim();
    String? priorityErr;
    String? commentErr;
    if (_selectedPriority == null || _selectedPriority!.isEmpty) {
      priorityErr = 'Выберите приоритет';
    }
    if (trimmed.isEmpty) {
      commentErr = 'Укажите описание проблемы';
    } else if (trimmed.length > problemDescriptionLimit) {
      commentErr = 'Описание не должно превышать $problemDescriptionLimit символов';
    }
    if (priorityErr != null || commentErr != null) {
      setState(() {
        _priorityError = priorityErr;
        _commentError = commentErr;
      });
      return;
    }
    Navigator.of(context).pop(
      ProblemReplacementResult.other(
        priority: _selectedPriority!,
        comment: trimmed,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.78;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: viewInsets.bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: _otherMode
              ? _buildOtherForm(cs, tt)
              : _buildProblemList(cs, tt),
        ),
      ),
    );
  }

  Widget _buildProblemList(ColorScheme cs, TextTheme tt) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_refreshing)
          const Padding(
            padding: EdgeInsets.only(bottom: 4),
            child: LinearProgressIndicator(minHeight: 2),
          ),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(
              AppConstants.spacingMD,
              AppConstants.spacingXS,
              AppConstants.spacingMD,
              AppConstants.spacingLG,
            ),
            children: [
              if (_problems.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppConstants.spacingSM),
                  child: Text(
                    'У этого оборудования нет других активных типовых '
                    'неисправностей. Переоформите проблему как «Другое».',
                    style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ),
              for (final problem in _problems) ...[
                Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => Navigator.of(context).pop(
                      ProblemReplacementResult.typical(
                        problem,
                        comment: widget.initialComment,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.warning_amber_rounded,
                            size: 20,
                            color: cs.primary,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              problem.title,
                              style: tt.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w500,
                                color: cs.onSurface,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
              ],
              if (_problems.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Divider(height: 1, color: cs.outlineVariant),
                ),
              Material(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => setState(() => _otherMode = true),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.edit_note_rounded,
                          size: 20,
                          color: cs.error,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                TypicalProblem.other.title,
                                style: tt.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Указать приоритет и комментарий',
                                style: tt.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                          color: cs.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildOtherForm(ColorScheme cs, TextTheme tt) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        AppConstants.spacingMD,
        0,
        AppConstants.spacingMD,
        AppConstants.spacingLG,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                onPressed: () => setState(() => _otherMode = false),
                icon: const Icon(Icons.arrow_back_rounded),
                tooltip: 'Назад',
                visualDensity: VisualDensity.compact,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  ProblemDirectionStrings.replaceProblemOtherTitle,
                  style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppConstants.spacingSM),
          Text(
            Strings.priority as String,
            style: tt.labelLarge?.copyWith(color: cs.onSurface),
          ),
          const SizedBox(height: AppConstants.spacingXS),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final priority in _priorities)
                ChoiceChip(
                  label: Text(priority.name as String),
                  selected: _selectedPriority == priority.value,
                  onSelected: (_) => setState(() {
                    _selectedPriority = priority.value;
                    _priorityError = null;
                  }),
                ),
            ],
          ),
          if (_priorityError != null) ...[
            const SizedBox(height: 4),
            Text(
              _priorityError!,
              style: tt.bodySmall?.copyWith(color: cs.error),
            ),
          ],
          const SizedBox(height: AppConstants.spacingMD),
          TextField(
            controller: _commentController,
            minLines: 3,
            maxLines: 5,
            maxLength: problemDescriptionLimit,
            maxLengthEnforcement: MaxLengthEnforcement.enforced,
            inputFormatters: const [
              Utf16LengthLimitingFormatter(problemDescriptionLimit),
            ],
            onChanged: (_) {
              if (_commentError != null) {
                setState(() => _commentError = null);
              }
            },
            decoration: InputDecoration(
              labelText: ScanConflictStrings.commentLabel,
              hintText: 'Опишите неисправность',
              errorText: _commentError,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: AppConstants.spacingMD),
          SizedBox(
            height: 48,
            child: ElevatedButton.icon(
              onPressed: _submitOther,
              icon: const Icon(Icons.check_rounded, size: 20),
              label: const Text(
                ProblemDirectionStrings.replaceProblemSaveAndSend,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
