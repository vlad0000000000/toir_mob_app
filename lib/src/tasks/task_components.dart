import 'package:flutter/material.dart';

import '../../global_state.dart';
import '../../strings.dart';
import '../design/app_constants.dart';
import '../design/app_theme.dart';
import '../model/task.dart';
import '../utils/search_text.dart';
import '../widgets/accent_bar_card.dart';
import '../widgets/component_path_text.dart';
import '../widgets/filter_sheet.dart';
import 'periodic_task_card.dart';
import 'task_deadline.dart';
import 'task_layout.dart';
import 'task_models.dart';

/// Имя группы ППР. Осмотры периодических задач, входящих в актуальный ППР,
/// собираются под ним и показываются в самом верху списка.
const String kPprGroupName = 'ППР';

/// Цвет раздела ППР — тот же на экране задач оборудования и на экране ППР.
const Color pprGroupColor = Colors.deepPurple;

/// Цвет полосы группы доработки — тот же предупреждающий, что у пометки.
const Color reworkGroupColor = Color(0xFFEA580C);

/// Нейтральный цвет полосы для периодичностей, которых нет в [periodColors]
/// (например, «Каждые 8 часов» на макете экрана блока).
const Color fallbackPeriodColor = Color(0xFF9CA3AF);

final Map<String, Color> periodColors = {
  kPprGroupName: pprGroupColor,
  'Назначенные задачи': const Color(0xFFE23636),
  'Однократно': const Color(0xFFE23636),
  'Ежедневно (каждые 2.5 часа)': const Color(0xFFE23636),
  'Каждые 12 часов': const Color(0xFFE23636),
  'Ежедневно': const Color(0xFFE23636),
  'Еженедельно': Colors.amber,
  '1 раз в неделю': Colors.amber,
  '1 раз в 2 недели': Colors.orange,
  'Ежемесячно': const Color(0xFF71B738),
  '1 раз в месяц': const Color(0xFF71B738),
  '1 раз в 3 месяца': Colors.teal,
  '1 раз в 6 месяцев': Colors.blue,
  '1 раз в год': Colors.blueGrey,
  '1 раз в 2 года': Colors.grey,
  '1 раз в 3 года': Colors.grey,
  'Автоматический счетчик обслуживания': const Color(0xFF71B738),
};

/// Порядок стандартных групп в списке. Вынесен отдельно от [periodColors],
/// чтобы все стандартные правила бэкенда (`Каждые 8 часов`, `1 раз в 10 дней`,
/// `1 раз в 2 месяца`) и группа `Для ППР` (для ролей без `ppr.view`) стояли на
/// своих местах, не меняя цвет полосы для правил без собственного цвета.
const List<String> _periodOrderNames = [
  kPprGroupName,
  'Для ППР',
  'Назначенные задачи',
  'Однократно',
  'Ежедневно (каждые 2.5 часа)',
  'Каждые 8 часов',
  'Каждые 12 часов',
  'Ежедневно',
  'Еженедельно',
  '1 раз в неделю',
  '1 раз в 10 дней',
  '1 раз в 2 недели',
  'Ежемесячно',
  '1 раз в месяц',
  '1 раз в 2 месяца',
  '1 раз в 3 месяца',
  '1 раз в 6 месяцев',
  '1 раз в год',
  '1 раз в 2 года',
  '1 раз в 3 года',
  'Автоматический счетчик обслуживания',
];

/// Порядок групп в списке. Группы ППР («ППР» и «ППР · Название») всегда
/// наверху: имена конкретных ППР заранее не известны и в [periodColors] их нет.
/// Задачи, возвращённые на доработку, — ещё выше ППР: их ждёт проверяющий.
/// Произвольные интервалы (`Каждые N ч/дн./нед./мес./г.`) и прочие неизвестные
/// подписи идут после стандартных групп (а не на уровне ППР, как раньше давал
/// `indexOf == -1`).
int _periodOrder(String period) {
  if (period == ReworkStrings.group) return -2;
  if (period.startsWith(kPprGroupName)) return -1;
  final index = _periodOrderNames.indexOf(period);
  return index == -1 ? _periodOrderNames.length : index;
}

final RegExp _customIntervalLabelPattern =
    RegExp(r'^Каждые\s+(\d+)\s+(ч|дн\.|нед\.|мес\.|г\.)$');

/// Длительность произвольной подписи периодичности в часах для упорядочивания
/// между собой (`Каждые 2 ч` < `Каждые 3 дн.` < `Каждые 2 нед.`).
int? _customIntervalHours(String period) {
  final match = _customIntervalLabelPattern.firstMatch(period.trim());
  if (match == null) return null;
  final value = int.tryParse(match.group(1) ?? '');
  if (value == null || value <= 0) return null;
  const multiplier = {
    'ч': 1,
    'дн.': 24,
    'нед.': 24 * 7,
    'мес.': 24 * 30,
    'г.': 24 * 365,
  };
  final unitHours = multiplier[match.group(2)];
  return unitHours == null ? null : value * unitHours;
}

int compareTaskGroups(String a, String b) {
  final byOrder = _periodOrder(a).compareTo(_periodOrder(b));
  if (byOrder != 0) return byOrder;
  final leftHours = _customIntervalHours(a);
  final rightHours = _customIntervalHours(b);
  if (leftHours != null && rightHours != null) {
    final byDuration = leftHours.compareTo(rightHours);
    if (byDuration != 0) return byDuration;
  } else if (leftHours != null) {
    return -1;
  } else if (rightHours != null) {
    return 1;
  }
  return a.compareTo(b);
}

/// Цвет полосы группы — с поправкой на доработку и именованные группы ППР.
Color? periodColorFor(String period) {
  if (period == ReworkStrings.group) return reworkGroupColor;
  return (period == 'Для ППР' || period.startsWith(kPprGroupName))
      ? pprGroupColor
      : periodColors[period];
}

/// Значение чипа «Периодичность» для группы: все группы ППР — одним чипом
/// «ППР», остальные — своим названием.
String taskFilterKeyOf(String period) =>
    period.startsWith(kPprGroupName) ? TaskFilterStrings.ppr : period;

/// Варианты чипов «Периодичность» в порядке экрана.
Map<String, String> taskGroupOptionsOf(Iterable<Checklist> checklists) {
  final keys = {
    for (final checklist in checklists) taskFilterKeyOf(checklist.period),
  }.toList()
    ..sort(compareTaskGroups);
  return {for (final key in keys) key: key};
}

/// Задача подходит под нормализованный поисковый запрос [query] — по названию,
/// описанию (например тексту проблемы), пути компонента или коду компонента.
bool taskMatchesQuery(Task task, String query) {
  if (query.isEmpty) return true;
  final periodic = task.periodicTask;
  final fields = <String?>[
    periodic?.title ?? TaskFilterStrings.assignedGroup,
    periodic?.description,
    task.nodeLabel,
    ...?task.targetPathCodes,
  ];
  for (final field in fields) {
    if (field != null && normalizeSearchText(field).contains(query)) {
      return true;
    }
  }
  return false;
}

/// Является ли задача разовой проблемой (новой с `problem_direction_mode`
/// либо legacy-заявкой с заголовком «Проблема»).
bool isProblemTask(Task task) =>
    task.access?.problemDirectionMode != null ||
    task.periodicTask?.title.trim().toLowerCase() == 'проблема';

/// Краткая строка превью описания задачи «Проблема», чтобы несколько проблем
/// на одном оборудовании отличались в списке и в блоке «Выбрано».
///
/// Строку `Направление: …` опускаем, если направление уже показано отдельной
/// подписью [scopeLabel].
String? problemTaskPreview(Task task, {String? scopeLabel}) {
  if (!isProblemTask(task)) return null;
  final raw = task.periodicTask?.description?.trim() ?? '';
  if (raw.isEmpty) return null;
  final hasScope = scopeLabel != null && scopeLabel.trim().isNotEmpty;
  final parts = <String>[];
  for (final line in raw.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    if (hasScope && trimmed.toLowerCase().startsWith('направление:')) continue;
    parts.add(trimmed);
  }
  if (parts.isEmpty) return null;
  return parts.join(' · ');
}

/// Отбор групп периодичности по выбранным чипам и поисковому запросу.
List<Checklist> filterTaskChecklists(
  List<Checklist> checklists,
  Set<String> groups,
  String normalizedQuery,
) {
  final result = <Checklist>[];
  for (final checklist in checklists) {
    if (groups.isNotEmpty &&
        !groups.contains(taskFilterKeyOf(checklist.period))) {
      continue;
    }
    final tasks = [
      for (final task in checklist.tasks)
        if (taskMatchesQuery(task, normalizedQuery)) task,
    ];
    if (tasks.isEmpty) continue;
    result.add(Checklist(checklist.period, tasks));
  }
  return result;
}

/// Рекурсивный отбор дерева компонентов по выбранным чипам и поисковому запросу.
List<ComponentSection> filterComponentSections(
  List<ComponentSection> sections,
  Set<String> groups,
  String normalizedQuery,
) {
  final result = <ComponentSection>[];
  for (final section in sections) {
    final checklists = filterTaskChecklists(
      section.checklists,
      groups,
      normalizedQuery,
    );
    final children = filterComponentSections(
      section.children,
      groups,
      normalizedQuery,
    );
    if (checklists.isEmpty && children.isEmpty) continue;
    result.add(
      ComponentSection(
        section.key,
        section.label,
        checklists,
        code: section.code,
        children: children,
      ),
    );
  }
  return result;
}

/// Область показа задач в фильтре экрана оборудования или блока:
/// - [all]: обе секции (по умолчанию);
/// - [directOnly]: только «На всё оборудование» / «На весь блок»;
/// - [nestedOnly]: только «По блокам» / «По узлам».
enum TaskHierarchyScope { all, directOnly, nestedOnly }

/// Выбранные условия листа «Фильтры» на экране оборудования и экране блока.
class TaskFilterSelection {
  final Set<String> groups;
  final TaskHierarchyScope scope;

  const TaskFilterSelection({
    this.groups = const {},
    this.scope = TaskHierarchyScope.all,
  });

  bool get isDefault => groups.isEmpty && scope == TaskHierarchyScope.all;

  int get activeCount =>
      groups.length + (scope == TaskHierarchyScope.all ? 0 : 1);

  TaskFilterSelection copyWith({
    Set<String>? groups,
    TaskHierarchyScope? scope,
  }) =>
      TaskFilterSelection(
        groups: groups ?? this.groups,
        scope: scope ?? this.scope,
      );
}

/// Отбор одного блока (прямые задачи и дочерние узлы) с учётом фильтра области.
ComponentSection filterBlockSection(
  ComponentSection block,
  Set<String> groups,
  String normalizedQuery, {
  TaskHierarchyScope scope = TaskHierarchyScope.all,
}) {
  if (groups.isEmpty &&
      normalizedQuery.isEmpty &&
      scope == TaskHierarchyScope.all) {
    return block;
  }
  return ComponentSection(
    block.key,
    block.label,
    scope == TaskHierarchyScope.nestedOnly
        ? const []
        : filterTaskChecklists(block.checklists, groups, normalizedQuery),
    code: block.code,
    children: scope == TaskHierarchyScope.directOnly
        ? const []
        : filterComponentSections(block.children, groups, normalizedQuery),
  );
}

/// Контурная иконка компонента (макеты 2, 3 и 4), отрисованная в точной
/// геометрии SVG `viewBox="0 0 24 24"` из макетов:
/// - блок: `<rect x="3" y="3" width="18" height="18" rx="2"/>` (`stroke-width: 2.4`);
/// - узел: `<circle cx="12" cy="12" r="9"/>` (`stroke-width: 2.4`);
/// - подузел: `<circle cx="12" cy="12" r="9"/>` (`stroke-width: 2.5`).
class TaskComponentGlyph extends StatelessWidget {
  final bool isBlock;
  final double size;

  /// Толщина обводки в координатах `viewBox="0 0 24 24"`, масштабируется
  /// пропорционально [size] (`strokeWidth * size / 24`) — точно как в SVG.
  final double strokeWidth;
  final double cornerRadius;
  final Color? color;

  const TaskComponentGlyph.block({
    super.key,
    this.size = 15,
    this.strokeWidth = 2.4,
    this.cornerRadius = 2.0,
    this.color,
  }) : isBlock = true;

  const TaskComponentGlyph.node({
    super.key,
    this.size = 14,
    this.strokeWidth = 2.4,
    this.color,
  })  : isBlock = false,
        cornerRadius = 0;

  const TaskComponentGlyph.subnode({
    super.key,
    this.size = 11,
    this.strokeWidth = 2.5,
    this.color,
  })  : isBlock = false,
        cornerRadius = 0;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final resolved = color ?? cs.onSurface;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _ComponentGlyphPainter(
          isBlock: isBlock,
          strokeWidth: strokeWidth,
          cornerRadius: cornerRadius,
          color: resolved,
        ),
      ),
    );
  }
}

class _ComponentGlyphPainter extends CustomPainter {
  final bool isBlock;
  final double strokeWidth;
  final double cornerRadius;
  final Color color;

  const _ComponentGlyphPainter({
    required this.isBlock,
    required this.strokeWidth,
    required this.cornerRadius,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 24.0;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth * scale
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    if (isBlock) {
      final rect = Rect.fromLTWH(3 * scale, 3 * scale, 18 * scale, 18 * scale);
      final rrect = RRect.fromRectAndRadius(
        rect,
        Radius.circular(cornerRadius * scale),
      );
      canvas.drawRRect(rrect, paint);
    } else {
      canvas.drawCircle(
        Offset(12 * scale, 12 * scale),
        9 * scale,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_ComponentGlyphPainter oldDelegate) =>
      oldDelegate.isBlock != isBlock ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.cornerRadius != cornerRadius ||
      oldDelegate.color != color;
}

/// Заголовок секции в верхнем регистре (`НА ВСЁ ОБОРУДОВАНИЕ`, `ПО БЛОКАМ`,
/// `НА ВЕСЬ БЛОК`, `ПО УЗЛАМ`).
class TaskSectionLabel extends StatelessWidget {
  final String text;
  final EdgeInsetsGeometry padding;

  const TaskSectionLabel(
    this.text, {
    super.key,
    this.padding = const EdgeInsets.fromLTRB(16, 14, 16, 8),
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: padding,
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.66,
          color: cs.onSurfaceVariant,
          height: 1.2,
        ),
      ),
    );
  }
}

/// Серая пилюля счётчика задач (макеты 2 и 3).
class TaskCountPill extends StatelessWidget {
  final int count;

  const TaskCountPill(this.count, {super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minWidth: 24, minHeight: 20),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppConstants.radiusFull),
      ),
      child: Text(
        '$count',
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: cs.onSurface,
          height: 1.2,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

/// Точка-разделитель между названием и кодом компонента (`Привод · ПРВ-01`).
class TaskCodeDot extends StatelessWidget {
  final double size;

  const TaskCodeDot({super.key, this.size = 3.5});

  @override
  Widget build(BuildContext context) {
    final isLight = Theme.of(context).brightness == Brightness.light;
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isLight
            ? const Color(0xFF9A958E)
            : cs.onSurfaceVariant.withValues(alpha: 0.7),
      ),
    );
  }
}

/// Код компонента рядом с названием (`target.path_codes`). Ширина
/// ограничена, длинный код обрезается многоточием (ревью 01.12.2026): иначе
/// на 360 px он вытеснил бы название или переполнил строку.
class TaskComponentCode extends StatelessWidget {
  final String code;
  final double fontSize;

  const TaskComponentCode(this.code, {super.key, required this.fontSize});

  /// Наибольшая ширина кода: название блока важнее.
  static const double maxWidth = 112;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: maxWidth),
      child: Text(
        code,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w500,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// Цвет вертикальной направляющей ветки дерева (макет 3).
Color taskTreeLineColor(BuildContext context, {bool secondary = false}) {
  final theme = Theme.of(context);
  if (theme.brightness == Brightness.light) {
    return secondary ? const Color(0xFFE5E0D8) : const Color(0xFFDDD7CE);
  }
  return theme.colorScheme.outlineVariant
      .withValues(alpha: secondary ? 0.55 : 0.8);
}

/// Цвет обводки вложенной карточки периодичности внутри узла (макет 3).
Color taskNestedCardBorderColor(BuildContext context) {
  final theme = Theme.of(context);
  if (theme.brightness == Brightness.light) {
    return const Color(0xFFDCD6CD);
  }
  return theme.colorScheme.outlineVariant;
}

/// Спокойный аккордеон периодичности (макеты 2 и 3): без вложенных белых
/// карточек — плоские строки задач с тонкими разделителями `0.5px`.
class TaskPeriodAccordionCard extends StatelessWidget {
  final Checklist checklist;
  final bool expanded;
  final VoidCallback onToggle;
  final bool nested;
  final bool selectable;
  final bool Function(Task task)? isTaskSelected;
  final ValueChanged<Task>? onSelectTask;
  final String? Function(Task task)? targetPathLabelOf;
  final EdgeInsetsGeometry? margin;

  const TaskPeriodAccordionCard({
    super.key,
    required this.checklist,
    required this.expanded,
    required this.onToggle,
    this.nested = false,
    this.selectable = false,
    this.isTaskSelected,
    this.onSelectTask,
    this.targetPathLabelOf,
    this.margin,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final borderColor = nested ? taskNestedCardBorderColor(context) : null;
    final stripeColor = periodColorFor(checklist.period) ?? fallbackPeriodColor;

    return AccentBarCard(
      margin: margin,
      accentColor: stripeColor,
      backgroundColor: cs.surfaceContainerLow,
      borderColor: borderColor,
      borderRadius: nested ? 14.0 : AccentBarCard.defaultBorderRadius,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onToggle,
              child: Padding(
                padding: nested
                    ? const EdgeInsets.fromLTRB(12, 12, 7.0, 12)
                    : const EdgeInsets.fromLTRB(14, 15, 13.0, 15),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        checklist.period,
                        style: TextStyle(
                          fontSize: nested ? 14 : 15,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                          height: 1.25,
                          letterSpacing: -0.1,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TaskCountPill(checklist.tasks.length),
                    const SizedBox(width: 8),
                    AnimatedRotation(
                      turns: expanded ? 0.5 : 0,
                      duration: const Duration(milliseconds: 180),
                      child: Icon(
                        Icons.expand_more_rounded,
                        size: 20,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (expanded) ...[
            Divider(
              height: 0.5,
              thickness: 0.5,
              color: cs.outlineVariant,
            ),
            for (var i = 0; i < checklist.tasks.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 0.5,
                  thickness: 0.5,
                  color: cs.outlineVariant,
                ),
              TaskRowItem(
                task: checklist.tasks[i],
                nested: nested,
                selectable: selectable,
                selected: isTaskSelected?.call(checklist.tasks[i]) ?? false,
                onSelect: onSelectTask == null
                    ? null
                    : () => onSelectTask!(checklist.tasks[i]),
                targetPathLabel: targetPathLabelOf?.call(checklist.tasks[i]),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

/// Строка задачи внутри спокойного аккордеона периодичности (макеты 2 и 3).
class TaskRowItem extends StatelessWidget {
  final Task task;
  final bool nested;
  final bool selectable;
  final bool selected;
  final VoidCallback? onSelect;

  /// Необязательная подпись пути назначения на момент выдачи (спецификация
  /// 1.1) — показывается в модальном выборе задач по QR-коду.
  final String? targetPathLabel;

  const TaskRowItem({
    super.key,
    required this.task,
    this.nested = false,
    this.selectable = false,
    this.selected = false,
    this.onSelect,
    this.targetPathLabel,
  });

  void _openCard(BuildContext context) {
    final periodic = task.periodicTask;
    if (periodic == null) return;
    showPeriodicTaskCard(
      context,
      periodic,
      usage: task.sparePartUsage,
      rework: task.isReturnedForRework ? task.access : null,
      task: task,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final scopeLabel = GlobalState.dataProvider.taskScopeLabelFor(task);
    final preview = problemTaskPreview(task, scopeLabel: scopeLabel);
    final hasCard = task.periodicTask != null;

    final VoidCallback? rowTap =
        selectable ? onSelect : (hasCard ? () => _openCard(context) : null);

    return Material(
      color: selected
          ? cs.primaryContainer.withValues(alpha: 0.7)
          : Colors.transparent,
      child: InkWell(
        onTap: rowTap,
        child: Padding(
          // Правый отступ подобран с учётом рамки `AccentBarCard` (`1px`) так,
          // чтобы центр кнопки `i` (36×36 для внешней и 32×32 для вложенной
          // карточки) лежал ровно на той же вертикальной оси `24px`, что и
          // стрелки раскрытия карточек и узлов.
          padding: nested
              ? const EdgeInsets.fromLTRB(12, 10, 1.0, 10)
              : const EdgeInsets.fromLTRB(14, 11, 5.0, 11),
          child: Row(
            children: [
              if (selectable) ...[
                Icon(
                  selected
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  color: selected ? cs.primary : cs.onSurfaceVariant,
                  size: 21,
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      task.periodicTask?.title ??
                          TaskFilterStrings.assignedGroup,
                      style: TextStyle(
                        fontSize: nested ? 13.5 : 14.5,
                        fontWeight: FontWeight.w500,
                        color: cs.onSurface,
                        height: 1.3,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (preview != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        preview,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          height: 1.25,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                    if (targetPathLabel != null &&
                        targetPathLabel!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      ComponentPathText(
                        targetPathLabel!,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontSize: 12,
                          height: 1.25,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                    if (scopeLabel != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        scopeLabel,
                        style:
                            tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                      ),
                    ],
                    if (!hasCard) TaskDeadlineLine(task: task),
                    if (task.isReturnedForRework && !hasCard) ...[
                      const SizedBox(height: 2),
                      Text(
                        [
                          ReworkStrings.badge,
                          if ((task.access?.returnComment ?? '').isNotEmpty)
                            ReworkStrings.reason(task.access!.returnComment!),
                        ].join(' · '),
                        style: tt.bodySmall?.copyWith(
                          color: cs.warning,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (hasCard)
                IconButton(
                  icon: const Icon(Icons.info_outline_rounded, size: 20),
                  color: cs.onSurfaceVariant,
                  style: IconButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: EdgeInsets.zero,
                    minimumSize:
                        nested ? const Size(32, 32) : const Size(36, 36),
                  ),
                  constraints: nested
                      ? const BoxConstraints.tightFor(width: 32, height: 32)
                      : const BoxConstraints.tightFor(width: 36, height: 36),
                  padding: EdgeInsets.zero,
                  onPressed: () => _openCard(context),
                  tooltip: 'Карточка периодической задачи',
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Карточка узла 1-го уровня с древовидной веткой внутри (макет 3):
/// круглая иконка узла `○`, название, счётчик, вертикальная направляющая
/// `#DDD7CE`, прямые периодичности узла и рекурсивные подузлы 2+ уровня.
class TaskNodeAccordionCard extends StatelessWidget {
  final ComponentSection node;
  final bool Function(String key) isExpanded;
  final ValueChanged<String> onToggle;
  final bool selectable;
  final bool Function(Task task)? isTaskSelected;
  final ValueChanged<Task>? onSelectTask;
  final String? Function(Task task)? targetPathLabelOf;
  final EdgeInsetsGeometry? margin;

  /// Заменить круглую иконку узла на квадратную иконку блока (используется
  /// при раскрытии совпавшего блока в режиме поиска на экране оборудования).
  final bool asBlock;

  const TaskNodeAccordionCard({
    super.key,
    required this.node,
    required this.isExpanded,
    required this.onToggle,
    this.selectable = false,
    this.isTaskSelected,
    this.onSelectTask,
    this.targetPathLabelOf,
    this.margin,
    this.asBlock = false,
  });

  static String nodeKey(ComponentSection section) => 'node:${section.key}';
  static String checklistKey(ComponentSection section, Checklist checklist) =>
      'period:${section.key}|${checklist.period}';

  /// Разворачивает все уровни подузлов (2-й, 3-й и глубже) в единый плоский
  /// список 2-го уровня: попадают только подузлы со своими задачами, чтобы не
  /// было пустых промежуточных строк и многоступенчатой «лесенки» отступов.
  static List<ComponentSection> _flattenSubnodes(
    List<ComponentSection> sections,
  ) {
    final result = <ComponentSection>[];
    void visit(ComponentSection section) {
      if (section.checklists.isNotEmpty) {
        result.add(section);
      }
      for (final child in section.children) {
        visit(child);
      }
    }

    for (final section in sections) {
      visit(section);
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final key = nodeKey(node);
    final expanded = isExpanded(key);
    final title =
        node.label.isEmpty ? TaskFilterStrings.componentUnnamed : node.label;
    final subnodes = _flattenSubnodes(node.children);

    return Padding(
      padding: margin ?? EdgeInsets.zero,
      child: Material(
        color: cs.surfaceContainerLow,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppConstants.radiusLG),
          side: BorderSide(
            color: cs.outlineVariant,
            width: AppConstants.borderWidthThin,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => onToggle(key),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 15, 14, 15),
                  child: Row(
                    children: [
                      asBlock
                          ? const TaskComponentGlyph.block()
                          : const TaskComponentGlyph.node(),
                      const SizedBox(width: 11),
                      Expanded(
                        child: _ComponentTitleWithCode(
                          title: title,
                          code: node.code,
                          titleStyle: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                            height: 1.25,
                            letterSpacing: -0.1,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      TaskCountPill(node.taskCount),
                      const SizedBox(width: 8),
                      AnimatedRotation(
                        turns: expanded ? 0.5 : 0,
                        duration: const Duration(milliseconds: 180),
                        child: Icon(
                          Icons.expand_more_rounded,
                          size: 20,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (expanded) ...[
              Divider(height: 0.5, thickness: 0.5, color: cs.outlineVariant),
              Padding(
                padding: const EdgeInsets.fromLTRB(23, 6, 6, 8),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(
                        color: taskTreeLineColor(context),
                        width: 1.5,
                      ),
                    ),
                  ),
                  padding: const EdgeInsets.only(left: 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < node.checklists.length; i++)
                        TaskPeriodAccordionCard(
                          checklist: node.checklists[i],
                          nested: true,
                          expanded: isExpanded(
                            checklistKey(node, node.checklists[i]),
                          ),
                          onToggle: () => onToggle(
                            checklistKey(node, node.checklists[i]),
                          ),
                          selectable: selectable,
                          isTaskSelected: isTaskSelected,
                          onSelectTask: onSelectTask,
                          targetPathLabelOf: targetPathLabelOf,
                          margin: EdgeInsets.only(
                            top: i == 0 ? 4 : 6,
                            bottom: i == node.checklists.length - 1 ? 4 : 0,
                          ),
                        ),
                      for (var i = 0; i < subnodes.length; i++) ...[
                        if (node.checklists.isNotEmpty || i > 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Divider(
                              height: 0.5,
                              thickness: 0.5,
                              color: cs.outlineVariant,
                            ),
                          ),
                        _SubnodeTreeSection(
                          section: subnodes[i],
                          isExpanded: isExpanded,
                          onToggle: onToggle,
                          selectable: selectable,
                          isTaskSelected: isTaskSelected,
                          onSelectTask: onSelectTask,
                          targetPathLabelOf: targetPathLabelOf,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Подузел 2-го (последнего) уровня внутри раскрытого основного узла:
/// отображает короткое имя подузла, счётчик его собственных задач и его группы
/// периодичности без дальнейшей рекурсии вглубь.
class _SubnodeTreeSection extends StatelessWidget {
  final ComponentSection section;
  final bool Function(String key) isExpanded;
  final ValueChanged<String> onToggle;
  final bool selectable;
  final bool Function(Task task)? isTaskSelected;
  final ValueChanged<Task>? onSelectTask;
  final String? Function(Task task)? targetPathLabelOf;

  const _SubnodeTreeSection({
    required this.section,
    required this.isExpanded,
    required this.onToggle,
    required this.selectable,
    this.isTaskSelected,
    this.onSelectTask,
    this.targetPathLabelOf,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isLight = Theme.of(context).brightness == Brightness.light;
    final key = TaskNodeAccordionCard.nodeKey(section);
    final expanded = isExpanded(key);
    final title = section.label.isEmpty
        ? TaskFilterStrings.componentUnnamed
        : section.label;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(AppConstants.radiusSM),
            onTap: () => onToggle(key),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 10, 8, 10),
              child: Row(
                children: [
                  TaskComponentGlyph.subnode(
                    color: isLight
                        ? const Color(0xFF525252)
                        : cs.onSurface.withValues(alpha: 0.78),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: _ComponentTitleWithCode(
                      title: title,
                      code: section.code,
                      titleStyle: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                        height: 1.25,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TaskCountPill(section.ownTaskCount),
                  const SizedBox(width: 8),
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: Icon(
                      Icons.expand_more_rounded,
                      size: 20,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (expanded)
          Container(
            margin: const EdgeInsets.only(left: 9, bottom: 4),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: taskTreeLineColor(context, secondary: true),
                  width: 1.5,
                ),
              ),
            ),
            padding: const EdgeInsets.only(left: 10, top: 2, bottom: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < section.checklists.length; i++)
                  TaskPeriodAccordionCard(
                    checklist: section.checklists[i],
                    nested: true,
                    expanded: isExpanded(
                      TaskNodeAccordionCard.checklistKey(
                        section,
                        section.checklists[i],
                      ),
                    ),
                    onToggle: () => onToggle(
                      TaskNodeAccordionCard.checklistKey(
                        section,
                        section.checklists[i],
                      ),
                    ),
                    selectable: selectable,
                    isTaskSelected: isTaskSelected,
                    onSelectTask: onSelectTask,
                    targetPathLabelOf: targetPathLabelOf,
                    margin: EdgeInsets.only(
                      top: i == 0 ? 2 : 6,
                      bottom: i == section.checklists.length - 1 ? 2 : 0,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Название компонента с опциональной точкой и кодом (`Привод · ПРВ-01`).
class _ComponentTitleWithCode extends StatelessWidget {
  final String title;
  final String? code;
  final TextStyle titleStyle;

  const _ComponentTitleWithCode({
    required this.title,
    required this.code,
    required this.titleStyle,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hasCode = code != null && code!.trim().isNotEmpty;
    if (!hasCode) {
      return Text(
        title,
        style: titleStyle,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }
    return Row(
      children: [
        Flexible(
          child: Text(
            title,
            style: titleStyle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 7),
        const TaskCodeDot(),
        const SizedBox(width: 7),
        Text(
          code!.trim(),
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            color: cs.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// Лист «Фильтры» экранов задач (оборудования и блока): выбор области показа
/// («Все» / «На всё оборудование» / «По блокам» или «Все» / «На весь блок» /
/// «По узлам») и раздел «Периодичность».
class TaskFilterSheet extends StatefulWidget {
  final Map<String, String> options;
  final Map<TaskHierarchyScope, String> scopeOptions;
  final TaskFilterSelection initial;
  final int Function(TaskFilterSelection filter) countFor;

  const TaskFilterSheet({
    super.key,
    required this.options,
    required this.scopeOptions,
    required this.initial,
    required this.countFor,
  });

  @override
  State<TaskFilterSheet> createState() => _TaskFilterSheetState();
}

class _TaskFilterSheetState extends State<TaskFilterSheet> {
  late TaskFilterSelection _draft = widget.initial;
  late int _count = widget.countFor(_draft);
  int _resets = 0;

  void _update(TaskFilterSelection next) {
    setState(() {
      _draft = next;
      _count = widget.countFor(next);
    });
  }

  @override
  Widget build(BuildContext context) {
    return FilterSheet(
      onReset: _draft.isDefault
          ? null
          : () {
              _resets++;
              _update(const TaskFilterSelection());
            },
      resultCount: _count,
      resultLabel: TaskFilterStrings.showResults,
      onApply: () => Navigator.of(context).pop(_draft),
      children: [
        if (widget.scopeOptions.isNotEmpty)
          FilterSection(
            key: ValueKey('scope#$_resets'),
            label: TaskFilterStrings.labelScope,
            count: _draft.scope == TaskHierarchyScope.all ? 0 : 1,
            child: Wrap(
              spacing: AppConstants.spacingSM,
              runSpacing: AppConstants.spacingSM,
              children: [
                for (final entry in widget.scopeOptions.entries)
                  FilterPillChip(
                    label: entry.value,
                    selected: _draft.scope == entry.key,
                    onTap: () => _update(_draft.copyWith(scope: entry.key)),
                  ),
              ],
            ),
          ),
        if (widget.options.isNotEmpty)
          FilterSection(
            key: ValueKey('periodicity#$_resets'),
            label: TaskFilterStrings.labelPeriodicity,
            count: _draft.groups.length,
            child: FilterChipGroup(
              options: widget.options,
              selected: _draft.groups,
              onChanged: (groups) => _update(_draft.copyWith(groups: groups)),
            ),
          ),
      ],
    );
  }
}
