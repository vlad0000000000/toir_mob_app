import '../../src/model/inventory_record.dart';
import '../../src/model/task.dart';
import 'task_layout.dart';

class Equipment {
  /// Задачи оборудования: сверху группы на всё оборудование, ниже секции
  /// компонентов ([buildTaskLayout]).
  final TaskLayout layout;
  final InventoryRecord machine;

  Equipment(this.machine, this.layout);
}

class Checklist {
  final String period;
  final List<Task> tasks;
  bool isExpanded;

  Checklist(this.period, this.tasks, {this.isExpanded = false});
}
